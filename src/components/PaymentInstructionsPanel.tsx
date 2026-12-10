import { HandCoins } from 'lucide-react';
import { ON_SITE_PAYMENT_MESSAGE, onSitePreparation } from '@shared/payment.ts';
import type { PaymentInstructions } from '@/lib/types';

/**
 * Paiement sur place : rappelle le mode choisi et ce qu'il faut préparer.
 * Aucune coordonnée (numéro, IBAN…) n'est affichée au public : l'encadreur
 * les communique au moment de son passage.
 */
export function PaymentInstructionsPanel({ instructions, amount, compact }: {
  instructions: PaymentInstructions | null | undefined; amount: string; compact?: boolean;
}) {
  if (!instructions) return null;
  return (
    <div className="rounded-2xl bg-[#1c1c24] p-4 text-[#e4e6f2]">
      <p className="flex items-center gap-2 text-sm font-bold text-gold-300">
        <HandCoins className="size-4.5" aria-hidden />
        {instructions.label} · à payer sur place
      </p>
      <p className="mt-1.5 text-sm leading-relaxed">{onSitePreparation(instructions.method, amount)}</p>
      {instructions.instructions?.trim() && !compact && (
        <p className="mt-2 text-sm whitespace-pre-line text-white/85">{instructions.instructions.trim()}</p>
      )}
      <p className="mt-2 text-xs text-white/70">{ON_SITE_PAYMENT_MESSAGE}</p>
    </div>
  );
}
