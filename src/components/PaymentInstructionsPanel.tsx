import { ExternalLink } from 'lucide-react';
import { MISSING_DETAILS_MESSAGE, paymentInstructionLines, referenceReminder } from '@shared/payment.ts';
import type { PaymentInstructions } from '@/lib/types';
import { Alert, CopyButton } from '@/components/ui';

/** Coordonnées de paiement réellement configurées (rien n'est inventé). */
export function PaymentInstructionsPanel({ instructions, reference, compact }: {
  instructions: PaymentInstructions | null | undefined; reference?: string; compact?: boolean;
}) {
  const lines = paymentInstructionLines(instructions);
  if (!instructions) return null;
  if (lines.length === 0) {
    return <Alert tone="warning">{MISSING_DETAILS_MESSAGE}</Alert>;
  }
  return (
    <div className="space-y-3">
      <dl className="divide-y divide-line rounded-xl border border-line bg-white">
        {lines.map((l) => (
          <div key={l.label} className="flex flex-wrap items-center justify-between gap-2 px-4 py-2.5">
            <dt className="text-sm text-muted">{l.label}</dt>
            <dd className="flex items-center gap-1 text-sm font-semibold break-all text-night">
              {l.href ? (
                <a href={l.href} target="_blank" rel="noopener noreferrer" className="inline-flex items-center gap-1 text-burgundy underline underline-offset-2">
                  Ouvrir le lien <ExternalLink className="size-3.5" aria-hidden />
                  <span className="sr-only">(nouvel onglet)</span>
                </a>
              ) : (
                <>
                  <span className={l.copyable ? 'font-mono' : undefined}>{l.value}</span>
                  {l.copyable && <CopyButton value={l.value} />}
                </>
              )}
            </dd>
          </div>
        ))}
      </dl>
      {instructions.instructions?.trim() && !compact && (
        <p className="text-sm whitespace-pre-line text-night-600">{instructions.instructions.trim()}</p>
      )}
      {reference && (
        <p className="rounded-lg bg-gold/15 px-3 py-2 text-sm text-night">
          <strong>Important :</strong> {referenceReminder(instructions.method, reference)}
        </p>
      )}
    </div>
  );
}
