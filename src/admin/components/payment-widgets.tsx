// Composants de traitement des paiements partagés (fiche réservation, page Paiements).
import { useState } from 'react';
import { ExternalLink, FileText } from 'lucide-react';
import { Button, DefinitionList, Field } from '@/components/ui';
import { useToast } from '@/components/Toaster';
import { rpc } from '@/lib/api';
import { AppError } from '@/lib/errors';
import { supabase } from '@/lib/supabase';
import { formatCents, formatCompactDateTime } from '@shared/format.ts';
import { useAdmin } from '../AdminContext';
import { AmountInput, ConfirmDialog, StatusBadge, centsToInput, parseEuros } from './common';
import { METHOD_LABEL, PROOF_STATUS } from '../lib/labels';
import type { ProofRecord } from '../lib/types';

export function ValidateDialog({ open, onClose, pay, due, onDone }: {
  open: boolean; onClose: () => void; pay: { id: string; amount_cents: number; method: string; transaction_reference: string | null }; due?: number; onDone: () => Promise<void> | void;
}) {
  const toast = useToast();
  const [amount, setAmount] = useState(centsToInput(pay.amount_cents));
  const cents = parseEuros(amount);
  return (
    <ConfirmDialog open={open} onClose={onClose} tone="success" confirmLabel="Valider le paiement"
      title="Valider le paiement"
      description="Vérifiez la réception effective des fonds (relevé bancaire, Wero, PayPal, caisse) avant de valider. Les billets sont émis automatiquement lorsque la réservation est entièrement payée."
      reason={{ label: 'Note interne (facultative)' }}
      onConfirm={async ({ reason }) => {
        if (cents === null || cents <= 0) throw new AppError('INVALID_INPUT', 'Montant invalide.');
        await rpc('admin_validate_payment', { p_payment_id: pay.id, p_amount_cents: cents, p_note: reason || null });
        toast.success(due !== undefined && cents < due ? 'Paiement partiel validé.' : 'Paiement validé.');
        await onDone();
      }}>
      <DefinitionList items={[
        ['Déclaré', `${formatCents(pay.amount_cents)} · ${METHOD_LABEL[pay.method] ?? pay.method}`],
        ['Référence', pay.transaction_reference ?? '—'],
        ...(due !== undefined ? [['Reste dû', formatCents(due)] as [string, string]] : []),
      ]} />
      <Field label="Montant effectivement reçu" required hint="Un montant inférieur au reste dû enregistre un paiement partiel." error={cents === null ? 'Montant invalide.' : undefined}>
        {({ id, describedBy, invalid }) => <AmountInput id={id} value={amount} onChange={setAmount} describedBy={describedBy} invalid={invalid} />}
      </Field>
    </ConfirmDialog>
  );
}

// ---------------------------------------------------------- Justificatifs --
export function ProofList({ proofs, onDone }: { proofs: ProofRecord[]; onDone: () => Promise<void> | void }) {
  const { can } = useAdmin();
  const toast = useToast();
  const [reviewing, setReviewing] = useState<{ proof: ProofRecord; accept: boolean } | null>(null);
  const open = async (p: ProofRecord) => {
    // URL signée valable 5 minutes (bucket privé, permission payments.read vérifiée par le stockage)
    const { data, error } = await supabase.storage.from('payment-proofs').createSignedUrl(p.storage_path, 300);
    if (error || !data?.signedUrl) {
      toast.error('Impossible d’ouvrir le justificatif (fichier supprimé ou droits insuffisants).');
      return;
    }
    window.open(data.signedUrl, '_blank', 'noopener,noreferrer');
  };
  return (
    <ul className="space-y-2">
      {proofs.map((p) => (
        <li key={p.id} className="flex flex-wrap items-center gap-2 rounded-lg bg-ivory px-3 py-2 text-sm">
          <FileText className="size-4 text-muted" aria-hidden />
          <span className="min-w-0 flex-1 truncate">{p.original_name ?? 'Justificatif'} <span className="text-xs text-muted">· {formatCompactDateTime(p.uploaded_at)}</span></span>
          <StatusBadge map={PROOF_STATUS} value={p.status} />
          <Button size="sm" variant="ghost" icon={<ExternalLink className="size-4" aria-hidden />} onClick={() => void open(p)}>Ouvrir</Button>
          {p.status === 'pending' && can('payments.validate') && (
            <>
              <Button size="sm" variant="ghost" onClick={() => setReviewing({ proof: p, accept: true })}>Accepter</Button>
              <Button size="sm" variant="ghost" onClick={() => setReviewing({ proof: p, accept: false })}>Refuser</Button>
            </>
          )}
        </li>
      ))}
      <ConfirmDialog open={reviewing !== null} onClose={() => setReviewing(null)} tone={reviewing?.accept ? 'success' : 'danger'}
        title={reviewing?.accept ? 'Accepter le justificatif' : 'Refuser le justificatif'}
        description="L’examen du justificatif ne valide pas le paiement : validez ensuite le paiement lui-même."
        reason={{ label: 'Note', required: !reviewing?.accept }}
        confirmLabel={reviewing?.accept ? 'Accepter' : 'Refuser'}
        onConfirm={async ({ reason }) => {
          await rpc('admin_review_proof', { p_proof_id: reviewing!.proof.id, p_accept: reviewing!.accept, p_note: reason || null });
          await onDone();
        }} />
    </ul>
  );
}

